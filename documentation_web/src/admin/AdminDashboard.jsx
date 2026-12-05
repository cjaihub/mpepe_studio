import React, { useEffect, useState } from 'react';
import { getApp } from 'firebase/app';
import { getFunctions, httpsCallable } from 'firebase/functions';
import { useCmsAdminAuth } from '../services/platformCmsClient';
import AdminCmsModal from '../components/AdminCmsModal';
import SupportTicketsAdmin from './SupportTicketsAdmin';
import WishIdeasAdmin from './WishIdeasAdmin';
import DashboardMoneyAdmin from './DashboardMoneyAdmin';
import ProfileOptionsAdmin from './ProfileOptionsAdmin';
import WebSalesAdmin from './WebSalesAdmin';
import { TeamAdmin, AuditLogAdmin } from './TeamAuditAdmin';
import './adminDashboard.css';

/**
 * `/admin` — exclusive Oneova admin workspace.
 * All admin data, CMS publishing, feedback moderation, and support tickets
 * are accessible solely here behind Firebase Admin authentication & Firestore rules.
 */
/**
 * Left menu, grouped. `need`: 'owner' (admins) or a staff role (money, moderation, support).
 * Pages whose data rules still require an admin stay owner-only until their rules take roles.
 */
const MENU = [
  { group: 'Overview', items: [{ id: 'money', label: 'Dashboard & money', need: 'owner' }] },
  { group: 'Money', items: [{ id: 'prices', label: 'Website prices', need: 'money' }] },
  { group: 'People', items: [{ id: 'tickets', label: 'Support tickets', need: 'owner' }, { id: 'feedback', label: 'User feedback', need: 'owner' }] },
  { group: 'App', items: [{ id: 'lists', label: 'App lists', need: 'owner' }, { id: 'cms', label: 'Docs & rules', need: 'owner' }] },
  { group: 'Company', items: [{ id: 'team', label: 'Team & roles', need: 'owner' }, { id: 'audit', label: 'Audit log', need: 'owner' }] },
];

function useAdminAccess(user, isAdmin) {
  const [access, setAccess] = useState(null);
  useEffect(() => {
    if (!user) { setAccess(null); return; }
    let live = true;
    httpsCallable(getFunctions(getApp()), 'adminMyAccess')({})
      .then((r) => live && setAccess(r.data))
      .catch(() => live && setAccess({ owner: !!isAdmin, roles: [] }));
    return () => { live = false; };
  }, [user, isAdmin]);
  return access;
}

export default function AdminDashboard() {
  const { user, isAdmin: cmsAdmin, roleLabel, loading, signInEmail, signInGoogle, signOutAdmin } = useCmsAdminAuth();
  const access = useAdminAccess(user, cmsAdmin);
  const owner = cmsAdmin || access?.owner === true;
  const can = (need) => owner || (need !== 'owner' && (access?.roles ?? []).includes(need));
  const isAdmin = owner || (access?.roles?.length ?? 0) > 0;
  const [activeTab, setActiveTab] = useState(() => {
    const h = window.location.hash.slice(1);
    return MENU.some((g) => g.items.some((i) => i.id === h)) ? h : 'money';
  });
  const shown = MENU.map((g) => ({ ...g, items: g.items.filter((i) => can(i.need)) })).filter((g) => g.items.length);
  const current = shown.flatMap((g) => g.items).find((i) => i.id === activeTab) ?? shown[0]?.items[0];
  const go = (id) => { setActiveTab(id); window.history.replaceState(null, '', `#${id}`); };
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const attempt = async (fn) => {
    setBusy(true);
    setError('');
    try {
      await fn();
    } catch (e) {
      setError(e?.message || 'Sign-in failed.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="wa-page">
      <header className="wa-topbar">
        <a href="/" className="wa-brand">Oneova <span>Admin</span></a>
        {user && (
          <div className="wa-user">
            <span>{user.email || user.uid}</span>
            {(owner ? 'owner' : access?.roles?.join(', ') || roleLabel) && <span className="wa-tag">{owner ? 'owner' : access?.roles?.join(', ') || roleLabel}</span>}
            <button type="button" className="wa-link" onClick={signOutAdmin}>Sign out</button>
          </div>
        )}
      </header>

      <div className={user && isAdmin ? 'wa-shell' : ''}>
      {user && isAdmin && (
        <nav className="wa-side" aria-label="Admin">
          {shown.map((g) => (
            <div key={g.group} className="wa-side-group">
              <span className="wa-side-title">{g.group}</span>
              {g.items.map((i) => (
                <button key={i.id} type="button" className={`wa-side-item ${current?.id === i.id ? 'is-active' : ''}`}
                  aria-current={current?.id === i.id ? 'page' : undefined} onClick={() => go(i.id)}>{i.label}</button>
              ))}
            </div>
          ))}
        </nav>
      )}
      <main className="wa-main">
        {loading || (user && !access && !cmsAdmin) ? (
          <p className="wa-muted wa-center">Checking your admin access…</p>
        ) : !user ? (
          <div className="wa-card wa-gate">
            <h2>Sign in to the admin dashboard</h2>
            <form
              onSubmit={(e) => {
                e.preventDefault();
                attempt(() => signInEmail(email, password));
              }}
            >
              <input className="cms-input" type="email" required placeholder="Email" value={email}
                onChange={(e) => setEmail(e.target.value)} />
              <input className="cms-input" type="password" required placeholder="Password" value={password}
                onChange={(e) => setPassword(e.target.value)} />
              <button type="submit" className="btn-primary" disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
            </form>
            <button type="button" className="btn-secondary" disabled={busy} onClick={() => attempt(signInGoogle)}>
              Continue with Google
            </button>
            {error && <p className="wa-error">{error}</p>}
          </div>
        ) : !isAdmin ? (
          <div className="wa-card wa-gate">
            <h2>Admin access required</h2>
            <p className="wa-muted">
              {user.email || user.uid} has no admin access. Ask an owner to give you a role in Team &amp; roles.
            </p>
            <button type="button" className="btn-secondary" onClick={signOutAdmin}>Switch account</button>
          </div>
        ) : current?.id === 'cms' ? (
          <AdminCmsModal isOpen embedded onClose={() => go('money')} />
        ) : current?.id === 'lists' ? (
          <ProfileOptionsAdmin />
        ) : current?.id === 'money' ? (
          <DashboardMoneyAdmin />
        ) : current?.id === 'prices' ? (
          <WebSalesAdmin />
        ) : current?.id === 'tickets' ? (
          <SupportTicketsAdmin />
        ) : current?.id === 'team' ? (
          <TeamAdmin />
        ) : current?.id === 'audit' ? (
          <AuditLogAdmin />
        ) : (
          <WishIdeasAdmin />
        )}
      </main>
      </div>
    </div>
  );
}
